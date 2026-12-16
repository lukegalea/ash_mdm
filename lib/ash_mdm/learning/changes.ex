# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Changes.ProposeMatchRules do
  @moduledoc """
  Fills a `:match_rule_proposal` from what people judged.

  Before the transaction, because it can take minutes on many verdicts: reads
  the active rule set and the source's verdicts and band table, and runs
  `AshMdm.Learning.propose/3`. Inside it: checks the rule set is still the
  active one, writes the learned rules as its draft successor
  (`:create_version`, as the proposing actor, so their grants on rule sets
  decide), and stores the result. The draft scores nothing.

  A person who asks (`automatic: false`) gets the best change there is, with
  its evidence whatever it shows. A schedule (`automatic: true`) only files one
  that clears `:max_chance`, while no other is waiting on the same rules, and
  once 10 more pairs have been judged than the last one had.

  Options: `:rule_set` and `:source`, as `AshMdm.Resources` takes them.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshMdm.Errors.NothingToPropose
  alias AshMdm.Learning

  @new_verdicts 10

  @impl true
  def change(changeset, opts, context) do
    changeset
    |> Ash.Changeset.before_transaction(&learn(&1, opts))
    |> Ash.Changeset.before_action(&file(&1, opts, context))
  end

  defp learn(changeset, opts) do
    golden_resource = Ash.Changeset.get_attribute(changeset, :golden_resource)
    scope = Ash.Changeset.get_attribute(changeset, :scope) || ""
    automatic? = Ash.Changeset.get_attribute(changeset, :automatic) == true
    tenant = changeset.tenant
    source = opts[:source]

    with true <- changeset.valid?,
         {:ok, base} <- active(opts[:rule_set], golden_resource, scope, tenant),
         earlier = earlier(changeset.resource, base, tenant),
         pairs = source.verdicts(golden_resource, scope, tenant),
         :ok <- due(automatic?, earlier, pairs),
         {:ok, %{id: band_table_id, band: band}} <- source.band(golden_resource, tenant),
         options = options(source, golden_resource, earlier, band, automatic?),
         options = walked(options, source, {golden_resource, scope, tenant, base}),
         {:ok, proposal} <- Learning.propose(base, pairs, options) do
      Ash.Changeset.put_context(changeset, :ash_mdm_learned, {base, band_table_id, proposal})
    else
      false ->
        changeset

      {:error, %_{} = error} ->
        Ash.Changeset.add_error(changeset, error)

      {:error, reason} ->
        Ash.Changeset.add_error(changeset, NothingToPropose.exception(reason: reason))
    end
  end

  defp active(rule_set, golden_resource, scope, tenant) do
    rule_set
    |> Ash.Query.filter(
      golden_resource == ^golden_resource and scope == ^scope and status == :active
    )
    |> Ash.read_one(tenant: tenant, authorize?: false)
    |> case do
      {:ok, nil} -> {:error, no_active_rules()}
      result -> result
    end
  end

  defp no_active_rules do
    Ash.Error.Changes.InvalidAttribute.exception(
      field: :golden_resource,
      message: "has no active match rule set"
    )
  end

  defp earlier(proposals, base, tenant) do
    proposals
    |> Ash.Query.filter(base_rule_set_id == ^base.id)
    |> Ash.Query.select([:status, :change_key, :replay])
    |> Ash.read!(tenant: tenant, authorize?: false)
  end

  defp due(false, _earlier, _pairs), do: :ok

  defp due(true, earlier, pairs) do
    judged = earlier |> Enum.map(&(&1.replay["verdicts"] || 0)) |> Enum.max(fn -> nil end)

    cond do
      Enum.any?(earlier, &(&1.status == :proposed)) -> {:error, :already_open}
      judged && length(pairs) - judged < @new_verdicts -> {:error, :nothing_new}
      true -> :ok
    end
  end

  defp options(source, golden_resource, earlier, band, automatic?) do
    asked = if automatic?, do: [], else: [max_chance: nil]
    declined = for %{status: :rejected, change_key: key} <- earlier, is_binary(key), do: key

    given =
      if function_exported?(source, :options, 1), do: source.options(golden_resource), else: []

    asked |> Keyword.merge(given) |> Keyword.merge(band: band, declined: declined)
  end

  defp walked(options, source, {golden_resource, scope, tenant, base}) do
    if function_exported?(source, :walk, 5),
      do: Keyword.put(options, :on_walk, &source.walk(golden_resource, scope, tenant, base, &1)),
      else: options
  end

  defp file(changeset, opts, context) do
    case changeset.context[:ash_mdm_learned] do
      nil ->
        changeset

      {base, band_table_id, proposal} ->
        file(changeset, base, band_table_id, proposal, opts, context)
    end
  end

  defp file(changeset, base, band_table_id, proposal, opts, context) do
    write = [tenant: changeset.tenant, actor: context.actor, authorize?: context.authorize?]

    with :ok <-
           AshMdm.Changes.ActivateProposedRules.current(
             opts[:rule_set],
             base.id,
             changeset.tenant
           ),
         {:ok, draft} <- draft(opts[:rule_set], base, proposal.rules, write) do
      Ash.Changeset.force_change_attributes(changeset, %{
        base_rule_set_id: base.id,
        rule_set_id: draft.id,
        band_table_id: band_table_id,
        proposer: "AshMdm.Learning #{Application.spec(:ash_mdm, :vsn)}",
        strategy: Atom.to_string(proposal.strategy),
        change_key: proposal.change_key,
        verdicts_digest: proposal.verdicts_digest,
        tuning: proposal.tuning,
        replay: proposal.replay,
        changed_pairs: proposal.changed_pairs,
        flips: proposal.flips,
        held_out_n: proposal.held_out_n,
        held_out_evidence: proposal.held_out_evidence
      })
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  defp draft(rule_set, base, rules, write) do
    rule_set
    |> Ash.Changeset.for_create(
      :create_version,
      %{from_rule_set_id: base.id, rules: rules, survivorship: base.survivorship},
      write
    )
    |> Ash.create()
  end
end

defmodule AshMdm.Changes.ActivateProposedRules do
  @moduledoc """
  A person adopts a proposal: its draft goes through the rule set's own
  `:activate` as that same person, in the proposal's transaction, so the rule
  set's gate, grants and refusals all apply, and a refusal there refuses the
  proposal.

  A proposal whose base is no longer the active set is stale: its replay
  compared the draft with rules that match nothing any more. It is refused.

  Option: `:rule_set`, the host's `:match_rule_set` resource.
  """

  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidAttribute

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.before_action(changeset, &activate(&1, opts[:rule_set], context))
  end

  defp activate(changeset, rule_set, context) do
    proposal = changeset.data
    write = [tenant: changeset.tenant, actor: context.actor, authorize?: context.authorize?]

    with :ok <- current(rule_set, proposal.base_rule_set_id, changeset.tenant),
         {:ok, draft} <- get(rule_set, proposal.rule_set_id, changeset.tenant),
         {:ok, _active} <-
           draft |> Ash.Changeset.for_update(:activate, %{}, write) |> Ash.update() do
      changeset
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  @doc false
  # Whether `id` is still the active set a proposal was learned against.
  def current(rule_set, id, tenant) do
    case get(rule_set, id, tenant) do
      {:ok, %{status: :active}} ->
        :ok

      {:ok, _no_longer} ->
        {:error,
         InvalidAttribute.exception(
           field: :base_rule_set_id,
           message: "the rule set this proposal was replayed against is no longer active"
         )}

      error ->
        error
    end
  end

  defp get(rule_set, id, tenant), do: Ash.get(rule_set, id, tenant: tenant, authorize?: false)
end
