# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Test.Repo.Migrations.AddMatchLearning do
  @moduledoc "What a match candidate keeps for later rules, and the rule proposals."

  use Ecto.Migration

  def change do
    alter table(:mdm_match_candidates) do
      add(:comparisons, :map)
      add(:rule_set_hash, :text)
    end

    create table(:mdm_match_rule_proposals, primary_key: false) do
      add(:id, :uuid, null: false, default: fragment("gen_random_uuid()"), primary_key: true)
      add(:status, :text, null: false, default: "proposed")
      add(:golden_resource, :text, null: false)
      add(:scope, :text, null: false, default: "")
      add(:base_rule_set_id, :uuid, null: false)
      add(:rule_set_id, :uuid, null: false)
      add(:band_table_id, :uuid)
      add(:proposer, :text, null: false)
      add(:automatic, :boolean, null: false, default: false)
      add(:strategy, :text)
      add(:change_key, :text)
      add(:verdicts_digest, :text, null: false)
      add(:tuning, {:array, :map}, null: false, default: [])
      add(:replay, :map, null: false)
      add(:held_out_n, :bigint, null: false, default: 0)
      add(:held_out_evidence, :text, null: false, default: "insufficient")
      add(:changed_pairs, {:array, :map}, null: false, default: [])
      add(:flips, :bigint, null: false, default: 0)
      add(:inserted_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')"))
      add(:updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')"))
    end

    create index(:mdm_match_rule_proposals, [:base_rule_set_id, :status],
             name: :mdm_match_rule_proposals_base_status_index
           )
  end
end
