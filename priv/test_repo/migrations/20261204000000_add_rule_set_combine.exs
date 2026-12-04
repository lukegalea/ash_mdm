# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Test.Repo.Migrations.AddRuleSetCombine do
  @moduledoc """
  A rule set's `combine`, on both rule set fixture tables. Existing rows take
  the weighted mean, which is how they were scored.
  """

  use Ecto.Migration

  def change do
    for table <- [:mdm_match_rule_sets, :mdm_tenant_match_rule_sets] do
      alter table(table) do
        add(:combine, :text, null: false, default: "weighted_mean")
      end
    end
  end
end
