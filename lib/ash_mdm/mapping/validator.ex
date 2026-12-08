# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Mapping.Validator do
  @moduledoc """
  The runtime validation set — the activate gate.

  Mirrors ash_strangler's compile-time verifiers as data checks. A mapping
  that cannot explain every target attribute of its `target_resource` is not
  valid, no matter how good the parts look: total accounting is the contract
  that makes replay deterministic and makes "what happened to this field" a
  question the mapping itself answers.

  Checks:

    1. **Unknown operator** — an op outside `AshMdm.Mapping.Evaluator.ops/0`.
       **Unknown target** — a `target_resource` outside
       `config :ash_mdm, :allowed_targets` (fails closed: no allowlist means
       every target is unknown).
    2. **Total accounting** — every public attribute of the target resource
       is mapped, constant, or explicitly `unmapped` **with a `because`**.
       An unexplained unmapped attribute is a validation error. On
       `:egress` the mapping reads backwards: rules account golden
       attributes by `path`, and each `target` must be a field declared in
       `observed_schema`. A target that exports `mdm_mapped_attributes/0`
       (a list of attribute names) is accounted on those attributes alone,
       whatever their visibility, and a listed name that is not one of its
       attributes is an `:unknown_mapped_attribute` error.
    3. **Decode totality + injectivity** — the value table covers every
       observed value of its path (`observed_schema`), or the rule declares
       a `default` that decodes what the table lacks; and no two keys decode
       to the same target value. A counterexample is reported either way.
    4. **Required paths** — a rule marked `required` must have its path
       present in `observed_schema`, or the mapping cannot be trusted against
       the source it was proposed from.
    5. **Cast compatibility** — on `:ingress`, a `cast` op must name the
       target attribute's own type. **Ambiguous date order** — a
       `parse_date` whose `order` is not `"mdy"` or `"dmy"` is refused when
       its path's observed values include a `D/M/YYYY`-style value (1-2
       digit day and month, `/` or `.` separators, 4-digit year, e.g.
       `1/2/2024` or `01.02.2024`); with no observed values for the path
       the check does not apply. **Digest normalisation** — a `digest`
       whose `normalize` is not one of `AshMdm.Digest.normalizations/0`.
    6. **Egress read-only refusal** — a rule marked `read_only` is refused
       when the mapping's direction is `:egress` input (write-back shape).

  `findings/2` returns `%{errors: [...], warnings: [...]}`; a mapping is
  valid iff `errors == []`.
  """

  @spec findings(map(), keyword()) :: %{errors: [map()], warnings: [map()]}
  def findings(mapping, _opts \\ []) do
    rules = decode_rules(mapping.field_rules)
    {target, mapped_attribute_errors} = mapped_attributes(mapping.target_resource)

    # Egress reads the mapping backwards: the PATH names the golden
    # attribute (accounted like ingress targets are), and the TARGET names
    # the customer's field (checked against their declared shape).
    direction_errors =
      if mapping.direction in [:egress, "egress"] do
        egress_unaccounted(rules, target) ++
          egress_unknown_targets(rules, mapping.observed_schema)
      else
        unaccounted_targets(rules, target) ++ cast_mismatches(rules, target)
      end

    errors =
      [
        unknown_ops(rules),
        unknown_targets(mapping.target_resource),
        mapped_attribute_errors,
        direction_errors,
        decode_problems(rules, mapping.observed_schema),
        missing_required_paths(rules, mapping.observed_schema),
        egress_read_only(rules, mapping.direction),
        ambiguous_date_orders(rules, mapping.observed_schema),
        digest_problems(rules)
      ]
      |> Enum.concat()

    %{errors: errors, warnings: []}
  end

  @doc "True iff the mapping would pass the activate gate."
  @spec valid?(map(), keyword()) :: boolean()
  def valid?(mapping, opts \\ []) do
    findings(mapping, opts).errors == []
  end

  defp decode_rules(%{"__struct__" => _}), do: []
  defp decode_rules(rules) when is_list(rules), do: rules
  defp decode_rules(_), do: []

  # ── 1. unknown operators ──────────────────────────────────────────────────

  defp unknown_ops(rules) do
    known = AshMdm.Mapping.Evaluator.ops()

    for rule <- rules,
        is_map(rule),
        op = rule["op"],
        op not in known do
      %{check: :unknown_op, op: op, target: rule["target"]}
    end
  end

  # ── 2. total accounting ───────────────────────────────────────────────────

  defp unaccounted_targets(rules, {:ok, target_attrs}) do
    accounted =
      rules
      |> Enum.filter(&is_map/1)
      |> Map.new(fn rule -> {rule["target"], rule} end)

    for %{name: name} <- target_attrs,
        finding = account_problem(Map.get(accounted, to_string(name)), name),
        finding != nil do
      finding
    end
  end

  defp unaccounted_targets(_rules, :unknown_target), do: []
  defp unaccounted_targets(_rules, {:unknown_target, _}), do: []

  # The egress mirror of the same two checks, on path/target instead of
  # target/path.
  defp egress_unaccounted(rules, {:ok, target_attrs}) do
    mapped_paths =
      rules
      |> Enum.filter(&is_map/1)
      # An `unmapped` rule declines a golden attribute by TARGET (its path
      # is nil); every other rule accounts the attribute it maps FROM.
      |> Map.new(fn rule ->
        key = if rule["op"] == "unmapped", do: rule["target"], else: rule["path"]
        {key, rule}
      end)

    for %{name: name} <- target_attrs,
        finding = account_problem(Map.get(mapped_paths, to_string(name)), name),
        finding != nil do
      finding
    end
  end

  defp egress_unaccounted(_rules, :unknown_target), do: []
  defp egress_unaccounted(_rules, {:unknown_target, _}), do: []

  defp egress_unknown_targets(rules, observed_schema) do
    declared = Map.new(observed_schema || %{}, fn {k, _} -> {k, true} end)

    # An  rule produces no output column: its target names the
    # golden attribute it declines, not a customer field.
    for rule <- rules,
        is_map(rule),
        rule["op"] != "unmapped",
        target = rule["target"],
        not Map.has_key?(declared, target) do
      %{check: :unknown_egress_target, target: target}
    end
  end

  defp account_problem(nil, name), do: %{check: :unaccounted_target, target: to_string(name)}

  defp account_problem(rule, name) do
    if rule["op"] == "unmapped" and blank?(rule["because"]) do
      %{check: :unmapped_without_because, target: to_string(name)}
    end
  end

  @unaccountable ~w(id organization_id inserted_at updated_at created_at version_id
    merged master_id
    created_on modified_on created_by_id modified_by_id created_on_behalf_by_id
    modified_on_behalf_by_id overridden_created_on import_sequence_number version_number
    state_code status_code lifecycle_status owning_business_unit_id
    owning_team_id owning_user_id owner_type owner_id)a

  defp unaccountable, do: @unaccountable

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  # ── 3. decode totality + injectivity ──────────────────────────────────────

  defp decode_problems(rules, observed_schema) do
    Enum.flat_map(rules, fn rule ->
      case rule do
        %{"op" => "decode", "args" => %{"table" => table}} = rule when is_map(table) ->
          decode_rule_problems(rule, table, observed_values(observed_schema, rule["path"]))

        %{"op" => "decode"} = rule ->
          [%{check: :missing_decode_table, target: rule["target"]}]

        _ ->
          []
      end
    end)
  end

  defp decode_rule_problems(rule, table, observed) do
    # Injectivity: two keys decoding to the same value.
    collisions =
      table
      |> Enum.group_by(fn {_k, v} -> to_string(v) end, fn {k, _} -> k end)
      |> Enum.filter(fn {_decoded, keys} -> length(keys) > 1 end)
      |> Enum.map(fn {decoded, keys} ->
        %{
          check: :decode_not_injective,
          decoded: decoded,
          keys: Enum.sort(keys),
          target: rule["target"]
        }
      end)

    # Totality against observed values, when the schema observed any. A rule
    # with a `default` decodes whatever its table lacks, so it is total.
    uncovered =
      case {rule["args"], observed} do
        {%{"default" => default}, _observed} when not is_nil(default) ->
          []

        {_args, values} when is_list(values) and values != [] ->
          for v <- values,
              not Map.has_key?(table, to_string(v)) do
            %{check: :decode_not_total, value: v, path: rule["path"], target: rule["target"]}
          end

        _ ->
          []
      end

    collisions ++ uncovered
  end

  defp observed_values(schema, path) when is_map(schema) do
    case Map.get(schema, path) || Map.get(schema, path && String.to_existing_atom(path)) do
      %{"values" => values} -> values
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp observed_values(_schema, _path), do: nil

  # ── 4. required paths ─────────────────────────────────────────────────────

  defp missing_required_paths(rules, observed_schema) when is_map(observed_schema) do
    for rule <- rules,
        is_map(rule),
        rule["required"] == true,
        path = rule["path"],
        not path_observed?(observed_schema, path) do
      %{check: :required_path_not_observed, path: path, target: rule["target"]}
    end
  end

  defp missing_required_paths(_rules, _schema), do: []

  defp path_observed?(schema, path) when is_map(schema) do
    root =
      path
      |> to_string()
      |> String.split(".")
      |> List.first()

    Enum.any?(schema, fn {key, _} -> to_string(key) == root end)
  end

  # ── 5. cast compatibility ─────────────────────────────────────────────────

  defp cast_mismatches(rules, {:ok, target_attrs}) do
    for rule <- rules,
        is_map(rule),
        rule["op"] == "cast",
        attr = find_attr(target_attrs, rule["target"]),
        attr != nil,
        declared = rule["args"]["type"],
        declared != nil,
        not cast_type_matches?(declared, attr.type) do
      %{check: :cast_type_mismatch, target: rule["target"], declared: declared, actual: attr.type}
    end
  end

  defp cast_mismatches(_rules, _target), do: []

  # A cast names the target attribute's own type. The rule stores it as the
  # evaluator's documented name (`"ci_string"`); the attribute's type is the
  # module (`Ash.Type.CiString`). The evaluator's `cast_types/0` is the one
  # vocabulary, so the two readings cannot drift; the module's own spelling
  # still matches, as it did before.
  defp cast_type_matches?(declared, type) when is_binary(declared) do
    case AshMdm.Mapping.Evaluator.cast_types() do
      %{^declared => module} -> module == type
      _not_a_cast_type -> to_string(declared) == to_string(type)
    end
  end

  defp cast_type_matches?(declared, type), do: to_string(declared) == to_string(type)

  defp find_attr(attrs, target) do
    Enum.find(attrs, fn a ->
      to_string(a.name) == to_string(target)
    end)
  end

  # ── 5b. ambiguous date orders ─────────────────────────────────────────────

  @slash_date ~r|^\d{1,2}[\/.]\d{1,2}[\/.]\d{4}$|

  defp ambiguous_date_orders(rules, observed_schema) do
    for rule <- rules,
        is_map(rule),
        rule["op"] == "parse_date",
        rule["args"]["order"] not in ["mdy", "dmy"],
        observed = observed_values(observed_schema, rule["path"]),
        is_list(observed),
        Enum.any?(observed, &(is_binary(&1) and Regex.match?(@slash_date, String.trim(&1)))) do
      %{check: :ambiguous_date_order, path: rule["path"], target: rule["target"]}
    end
  end

  # ── 5c. digest normalisation ──────────────────────────────────────────────

  # A digest's normalisation is stated, never defaulted: an email digested
  # without lowercasing would not match the same address typed in capitals.
  defp digest_problems(rules) do
    for rule <- rules,
        is_map(rule),
        rule["op"] == "digest",
        normalize <- [get_in(rule, ["args", "normalize"])],
        normalize not in AshMdm.Digest.normalizations() do
      %{check: :bad_digest_normalize, normalize: normalize, target: rule["target"]}
    end
  end

  # ── 6. egress read-only refusal ───────────────────────────────────────────

  defp egress_read_only(rules, direction) do
    if direction == :egress or direction == "egress" do
      for rule <- rules,
          is_map(rule),
          rule["read_only"] == true do
        %{check: :egress_read_only_rule, target: rule["target"]}
      end
    else
      []
    end
  end

  # ── target introspection ──────────────────────────────────────────────────

  # The host supplies its golden-resource allowlist as config — a mapping
  # may only target what the host declares. Resolving arbitrary user input
  # with Module.concat would mint atoms (Iron Law #10) and let a mapping
  # point at any compiled resource.
  defp unknown_targets(name) do
    allowlisted? =
      case Application.get_env(:ash_mdm, :allowed_targets) do
        m when is_map(m) -> Map.has_key?(m, name)
        _ -> false
      end

    if allowlisted? do
      []
    else
      # FAIL CLOSED: no allowlist configured, or a target outside it, is an
      # error — never an unaccounted free pass.
      [%{check: :unknown_target, target: name}]
    end
  end

  @doc """
  The attributes a golden resource must account for, resolved through the
  host's allowlist: `{:ok, [%{name:, type:}]}` or `{:unknown_target, name}`.
  """
  def accountable_attributes(name) when is_binary(name), do: target_attributes(name, [])

  @doc "An `:unknown_target` finding unless the host's allowlist admits this resource."
  def unknown_target_findings(name), do: unknown_targets(name)

  defp target_attributes(name, _opts) when is_binary(name) do
    case target_module(name) do
      nil -> {:unknown_target, name}
      mod -> target_attributes(mod, [])
    end
  end

  defp target_attributes(mod, _opts) when is_atom(mod) do
    if function_exported?(mod, :spark_dsl_config, 0) do
      attrs =
        mod
        |> Ash.Resource.Info.attributes()
        |> Enum.reject(&(&1.name in unaccountable()))
        # Total accounting is about the data a source maps onto: internal
        # state (merge metadata, workflow fields) is framework business,
        # same as the unaccountable CDM system columns below.
        |> Enum.reject(&(&1.public? == false))
        |> Enum.map(&%{name: &1.name, type: &1.type})

      {:ok, attrs}
    else
      {:unknown_target, mod}
    end
  end

  # A target that exports `mdm_mapped_attributes/0` names the attributes its
  # mappings write, and total accounting covers those alone: its other
  # columns (a create-only partition key, a digest a change derives) are the
  # resource's own business, not something every mapping must decline. A
  # listed name that is not an attribute of the target is an error, so a typo
  # cannot drop an attribute from accounting unnoticed. Returns the
  # attributes to account for and those errors.
  defp mapped_attributes(name) do
    with mod when is_atom(mod) and not is_nil(mod) <- target_module(name),
         true <- Code.ensure_loaded?(mod),
         true <- function_exported?(mod, :spark_dsl_config, 0),
         true <- function_exported?(mod, :mdm_mapped_attributes, 0) do
      attributes = Ash.Resource.Info.attributes(mod)
      known = MapSet.new(attributes, &to_string(&1.name))
      governed = Enum.map(mod.mdm_mapped_attributes(), &to_string/1)

      {{:ok,
        for(
          attribute <- attributes,
          to_string(attribute.name) in governed,
          do: %{name: attribute.name, type: attribute.type}
        )},
       for(
         name <- governed,
         not MapSet.member?(known, name),
         do: %{check: :unknown_mapped_attribute, target: name}
       )}
    else
      _ -> {target_attributes(name, []), []}
    end
  end

  defp target_module(name) when is_binary(name) do
    case Application.get_env(:ash_mdm, :allowed_targets) do
      allowlist when is_map(allowlist) -> Map.get(allowlist, name)
      _ -> nil
    end
  end

  defp target_module(mod) when is_atom(mod), do: mod

  # Framework-owned attributes a mapping never accounts for: identity,
  # tenancy, provenance and lifecycle columns are the base's business. The
  # CDM system-attribute set (Dataverse's) is included by name so hosts on
  # a platform base need no per-host opts.
end
