# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/lukegalea/ash_mdm"

  def project do
    [
      app: :ash_mdm,
      version: @version,
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      description: """
      Master data management machinery for Ash: versioned schema mappings as
      data, deterministic entity resolution with rules-as-data, survivorship
      and non-destructive merge over golden records. Resource macros in the
      ash_discrete_business_events style — the host instantiates them on its
      own platform base and keeps its own policies.
      """,
      source_url: @source_url,
      deps: deps(),
      package: package()
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # Test-only: the static checks behind test/serial_files_guard_test.exs.
      {:scoped_env, github: "lukegalea/scoped_env", tag: "v0.1.0", only: :test, runtime: false},
      # BIZEV-3/4 floors: temporal SourceRecord landing and the event ledger.
      {:ash, "~> 3.34"},
      {:ash_postgres, "~> 2.14"},
      # Owns the keyed-digest contract (E.164 phones); `AshMdm.Digest` delegates to it.
      {:ash_discrete_business_events, github: "lukegalea/ash_discrete_business_events"},
      {:spark, "~> 2.0"},
      {:jason, "~> 1.4"},
      {:ash_provenance, github: "lukegalea/ash_provenance"},
      # The search kernel behind `AshMdm.Induction`, which is compiled only when a
      # host has it. Optional because it is not MIT: a host reads its licence
      # (LicenseRef-Individual-Use-1.0) and adds it itself, or goes without.
      {:ash_induction, github: "lukegalea/ash_induction", optional: true},
      # Required by Spark.Formatter, which formats the DSL blocks.
      {:sourceror, "~> 1.7", only: [:dev, :test]},
      # Dev-and-test-only: the laws judge (`mix ash_agent.laws`), run by
      # scripts/iron-laws.sh in CI. runtime: false keeps it out of consumers'
      # dependency graphs.
      {:ash_agent_tools, github: "lukegalea/ash_agent_tools", only: [:dev, :test], runtime: false}
    ]
  end

  defp package do
    [
      maintainers: ["Luke Galea"],
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv .formatter.exs mix.exs README.md LICENSE usage-rules.md CHANGELOG.md)
    ]
  end
end
