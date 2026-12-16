# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Test.Repo.Migrations.AddCandidateAudit do
  @moduledoc "The band a pair drawn for a random check was given."

  use Ecto.Migration

  def change do
    alter table(:mdm_match_candidates) do
      add(:audit_of, :text)
    end
  end
end
