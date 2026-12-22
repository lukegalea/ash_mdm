# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: ~w(
      test/attribute_assertion_test.exs
      test/completeness_profile_test.exs
      test/digest_test.exs
      test/golden_pair_candidate_test.exs
      test/mapping_diff_test.exs
      test/mapping_lifecycle_test.exs
      test/match_rule_activation_test.exs
      test/match_rule_proposal_test.exs
      test/rule_set_content_hash_test.exs
      test/sensitive_assertion_test.exs
      test/tuning_test.exs
    )
end
